import WebKit

/// One profile's own things: history, Favourites, recently closed tabs, and cookies and website
/// data. Personal's are the browser's usual stores and files, so nothing moves when Profiles is
/// switched on. Each profile's set is made once, when its first window opens.
@MainActor
final class ProfileSpace {
    let id: UUID
    let history: HistoryStore
    let bookmarks: BookmarkStore
    let recentlyClosed: RecentlyClosed
    /// Its Orbits (named sets of tabs) and their pinned pages.
    let orbits: OrbitStore
    /// Which sites may use the camera and microphone (Settings › Websites).
    let permissions: SitePermissionStore
    /// Personal: the default store. Others: their own persistent store, kept apart by WebKit.
    let dataStore: WKWebsiteDataStore

    var isPersonal: Bool { id == Profiles.personalID }
    var profile: Profile { Profiles.resolve(id) }

    private static var spaces: [UUID: ProfileSpace] = [:]

    static var personal: ProfileSpace { space(for: Profiles.personalID) }

    /// Quitting: every open profile's history, Favourites and closed tabs written now, and waited for. Only
    /// Personal's were, so a Work window's last few seconds of history, or a bookmark just added, were lost.
    /// Every profile's history, bookmarks and closed tabs, each written once (quitting wrote Personal's twice:
    /// on their own, then again here with the other profiles').
    static func saveAll() {
        // One deleted a moment ago (`erase` comes 1.5 seconds after) goes now: quitting first, its history and
        // bookmarks were written again and stayed on disk for good.
        for id in deleting { eraseFiles(id) }
        for space in spaces.values {
            space.history.save(waiting: true)
            space.bookmarks.saveNow(waiting: true)
            space.recentlyClosed.flush()
        }
        if spaces[Profiles.personalID] == nil {   // no Personal window this time: its stores are still saved
            HistoryStore.shared.save(waiting: true)
            BookmarkStore.shared.saveNow(waiting: true)
            RecentlyClosed.shared.flush()
        }
        Save4Later.shared.flush()   // written off the main thread: the last page kept before ⌘Q lands first
    }

    /// How long history is kept was changed: old pages go now in every open profile (the rest when they open).
    static func pruneHistories() {
        HistoryStore.shared.prune()
        for space in spaces.values where !space.isPersonal { space.history.prune() }
    }

    static func space(for id: UUID) -> ProfileSpace {
        if let space = spaces[id] { return space }
        let space = ProfileSpace(id: id)
        spaces[id] = space
        return space
    }

    /// Where a profile's own files are kept (Personal's stay in the main folder).
    static func folder(_ id: UUID) -> URL {
        AppPaths.support.appendingPathComponent("Profiles", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Where a profile keeps its camera and microphone answers.
    private static func permissionsFile(_ id: UUID) -> URL {
        (id == Profiles.personalID ? AppPaths.support : folder(id)).appendingPathComponent("SitePermissions.json")
    }

    /// Shredding a site: its camera and microphone answers go in every profile (straight from the
    /// file for a profile whose windows haven't opened since launch).
    static func forgetPermissions(site: String) {
        for profile in Profiles.all() {
            _ = (spaces[profile.id]?.permissions ?? SitePermissionStore(file: permissionsFile(profile.id))).forget(site: site)
        }
        // And what open private windows were told, kept in memory: shredded from a private window, the site still had
        // the camera or microphone answer given there.
        for window in AppDelegate.shared?.allWindows ?? [] where window.isPrivate {
            _ = window.permissionStore.forget(site: site)
        }
    }

    private init(id: UUID) {
        self.id = id
        if id == Profiles.personalID {
            history = .shared
            bookmarks = .shared
            recentlyClosed = .shared
            orbits = OrbitStore(file: AppPaths.support.appendingPathComponent("Orbits.json"))
            permissions = SitePermissionStore(file: Self.permissionsFile(id))
            dataStore = .default()
        } else {
            let folder = Self.folder(id)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            history = HistoryStore(file: folder.appendingPathComponent("history.json"))
            bookmarks = BookmarkStore(file: folder.appendingPathComponent("bookmarks.json"))
            recentlyClosed = RecentlyClosed(file: folder.appendingPathComponent("recently-closed.json"))
            orbits = OrbitStore(file: folder.appendingPathComponent("Orbits.json"))
            permissions = SitePermissionStore(file: Self.permissionsFile(id))
            dataStore = WKWebsiteDataStore(forIdentifier: id)
        }
    }

    /// Every profile's website data store: Personal's, then each profile's (made only for this
    /// when its windows haven't opened since launch).
    static func allDataStores() -> [WKWebsiteDataStore] {
        Profiles.all().map { profile in
            if profile.isPersonal { return WKWebsiteDataStore.default() }
            return spaces[profile.id]?.dataStore ?? WKWebsiteDataStore(forIdentifier: profile.id)
        }
    }

    /// Website data of profiles deleted earlier, left when it couldn't be removed then (a page still had it open):
    /// removed now, before any page could. It stayed on disk for good, cookies and all.
    static func removeOrphanedStores() {
        let known = Set(Profiles.all().map(\.id))
        WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
            MainActor.assumeIsolated {
                for id in ids where !known.contains(id) && spaces[id] == nil {
                    WKWebsiteDataStore.remove(forIdentifier: id) { _ in }
                }
            }
        }
    }

    /// Profiles whose windows are closing before `erase`.
    static var deleting: Set<UUID> = []

    /// Its files, and what it kept in settings.
    private static func eraseFiles(_ id: UUID) {
        guard id != Profiles.personalID else { return }
        deleting.remove(id)
        spaces[id] = nil
        try? FileManager.default.removeItem(at: folder(id))
        // What it kept in settings: its empty bookmark folders' names, and the sites taken out of its start page's
        // suggestions (sites it had been to). They stayed for good.
        UserDefaults.standard.removeObject(forKey: BookmarkStore.emptyFoldersDefaultsKey(folder(id).appendingPathComponent("bookmarks.json")))
        UserDefaults.standard.removeObject(forKey: "startPage.hiddenSuggestions.\(id.uuidString)")
        UserDefaults.standard.removeObject(forKey: "startPage.hiddenSuggestions.\(id.uuidString).trips")
        UserDefaults.standard.removeObject(forKey: "orbits.last.\(id.uuidString)")   // the Orbit its windows last showed (WindowOrbits)
    }

    /// A deleted profile: its files and its cookies and website data go (its windows are closed first).
    static func erase(_ id: UUID) {
        guard id != Profiles.personalID else { return }
        eraseFiles(id)
        HeadStartPicks.forget(profile: id)   // the sites Head Start had learned from its History, kept in memory
        WKWebsiteDataStore.remove(forIdentifier: id) { error in
            if let error { NSLog("Ufolio: a deleted profile's website data couldn't be removed yet: \(error.localizedDescription)") }
        }
    }
}
