import Combine
import Foundation

struct Bookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var url: URL
    /// The folder it's in (nil = not in a folder).
    var folder: String?
}

/// Bookmarks, in Ufolio2's file (Hush Browser/bookmarks.json), so they're there after the update
/// and Macs on either version sync. The bookmarks window and bar come with Plan 2.
final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore(file: AppPaths.support.appendingPathComponent("bookmarks.json"))

    /// Not @Published: through the wrapper, adding one copied them all. Views are told after each change.
    private(set) var items: [Bookmark] = [] { didSet { objectWillChange.send(); itemsChanged.send() } }
    /// After each change to `items` (what `$items` was).
    let itemsChanged = PassthroughSubject<Void, Never>()
    /// Each bookmark's page key (`key`), worked out once per address: adding one worked it out again for every bookmark
    /// (5,000 took 2.7 s, stress test 19 December 2026).
    private var keys: [UUID: (url: URL, key: String)] = [:]
    private func cachedKey(_ mark: Bookmark) -> String {
        if let known = keys[mark.id], known.url == mark.url { return known.key }
        let key = Self.key(mark.url)
        keys[mark.id] = (mark.url, key)
        return key
    }
    private let file: URL?

    /// `file` nil: kept in memory only (tests).
    init(file: URL?) {
        self.file = file
        emptyFoldersKey = file.map(BookmarkStore.emptyFoldersDefaultsKey)
        guard let file else { return }
        switch AppPaths.read([Bookmark].self, from: file) {
        case .found(let saved): items = saved
        case .damaged: items = []; startedDamaged = true   // an unreadable file is kept as a copy
        case .unreadable: keepFile = true   // there but couldn't be opened: never saved over
        case .none:
            items = Self.starters.map { Bookmark(title: $0.title, url: $0.url) }   // first launch only
            save()
        }
    }
    /// The file is there but couldn't be read, so saving would wipe the bookmarks in it.
    private var keepFile = false
    /// Whether `items` are really your bookmarks. Not when the file couldn't be read: the list is
    /// empty then, and Sync would tell your other Macs every bookmark was deleted.
    var isUsable: Bool { !keepFile && !startedDamaged }
    /// Whether Sync may put bookmarks here (also when the file was damaged: that's how they come back).
    var canTakeFromSync: Bool { !keepFile }
    /// The file was there but damaged, so `items` started empty, though they aren't: until the first change here (or
    /// Sync's), the empty list isn't sent, or every Mac would delete all its bookmarks.
    private var startedDamaged = false

    /// The bookmarks a new Ufolio starts with (as Ufolio2: Sync leaves them out when joining).
    static let starters: [(title: String, url: URL)] = [
        ("Google", URL(string: "https://www.google.com")!),
        ("Wikipedia", URL(string: "https://www.wikipedia.org")!),
        ("GitHub", URL(string: "https://github.com")!),
        ("X", URL(string: "https://x.com")!),
        ("Amazon", URL(string: "https://www.amazon.com")!),
    ]

    /// False if it was a bookmark already.
    @discardableResult
    func add(url: URL, title: String, folder: String? = nil) -> Bool {
        // Into a folder: only not twice in that folder. A page bookmarked elsewhere was left out of a new folder
        // (Add Bookmarks for Open Tabs made folders with pages missing).
        // The page's own key worked out once, not again beside every bookmark (Add Bookmarks for Open Tabs, many times over).
        let key = Self.key(url)
        guard !items.contains(where: { (folder == nil || $0.folder == folder) && cachedKey($0) == key }) else { return false }
        // A page's own title, kept to a sensible length (as History keeps it): a page can make it a megabyte long.
        items.append(Bookmark(title: HistoryStore.keptTitle(title), url: url, folder: folder))
        if let folder, emptyFolders.contains(folder) { emptyFolders.removeAll { $0 == folder } }   // not empty now
        save()
        return true
    }

    /// Add to Favourites: refused only if it's already a Favourite. (Through add(url:), a page bookmarked in a
    /// folder was quietly not added, and the menu item did nothing.)
    @discardableResult
    func addFavourite(url: URL, title: String) -> Bool {
        let key = Self.key(url)
        guard !favourites.contains(where: { cachedKey($0) == key }) else { return false }   // (cached, as in add)
        items.append(Bookmark(title: HistoryStore.keptTitle(title), url: url, folder: nil))
        save()
        return true
    }

    func remove(_ bookmark: Bookmark) { remove(ids: [bookmark.id]) }

    func remove(ids: Set<UUID>) {
        let was = Set(items.filter { ids.contains($0.id) }.compactMap(\.folder))
        items.removeAll { ids.contains($0.id) }
        for id in ids { keys[id] = nil }   // the key cache kept every bookmark ever removed
        keepEmptied(was)
        save()
    }

    /// Folders that lost their last bookmark stay, empty (a folder vanished when you deleted or moved its last one).
    private func keepEmptied(_ names: Set<String>) {
        let still = Set(items.compactMap(\.folder))
        for name in names.sorted() where !still.contains(name) && !emptyFolders.contains(name) && !Self.isFavouritesFolder(name) {
            emptyFolders.append(name)
        }
    }

    // MARK: Editing (the History & Bookmarks window)

    func update(_ id: UUID, title: String, url: URL) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        // Changed on a copy and put back once: each change to `items` itself is told to everything watching it (the
        // Library's duplicate check, the star, Sync), so a loop over them told them once per bookmark.
        var list = items
        list[i].title = title
        list[i].url = url
        items = list
        save()
    }

    func move(_ ids: Set<UUID>, toFolder folder: String?) {
        // Nothing of ours (a bookmark dragged from another profile's window, or gone by Sync since): an empty folder it
        // was dropped on was taken for filled, and vanished.
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        let was = Set(items.filter { ids.contains($0.id) }.compactMap(\.folder))
        var list = items   // put back once (see update)
        for i in list.indices where ids.contains(list[i].id) { list[i].folder = folder }
        items = list
        if let folder, emptyFolders.contains(folder) { emptyFolders.removeAll { $0 == folder } }   // (each write is announced)
        keepEmptied(was)
        save()
    }

    /// Drag to reorder within one folder (nil: not in a folder); the rest keep their places.
    func reorder(in folder: String?, from source: IndexSet, to destination: Int) {
        // Favourites (nil) lists the bookmarks in no folder and those in a Favourites folder, as the window does.
        let slots = items.indices.filter { folder == nil ? Self.isFavouritesFolder(items[$0].folder) : items[$0].folder == folder }
        var group = slots.map { items[$0] }
        // Rows from a list a moment old (Sync removed some just before the drag): only those still here.
        let source = IndexSet(source.filter { $0 < group.count })
        guard !source.isEmpty else { return }
        let destination = min(max(destination, 0), group.count)
        let moving = source.sorted().map { group[$0] }
        let before = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { group.remove(at: index) }
        group.insert(contentsOf: moving, at: min(destination - before, group.count))
        var list = items   // put back once (see update)
        for (slot, bookmark) in zip(slots, group) { list[slot] = bookmark }
        guard list != items else { return }   // dropped where it was
        items = list
        save()
    }

    /// Folders, in the order they first appear, then empty ones you made.
    /// Favourites: bookmarks in no folder, and those in a folder called Favourites (as Safari's,
    /// imported). One meaning everywhere: the Favourites bar, the start page, Head Start.
    static func isFavouritesFolder(_ name: String?) -> Bool {
        guard let name else { return true }
        return ["favourites", "favorites", "favourites bar", "favorites bar"].contains(name.lowercased())
    }
    var favourites: [Bookmark] { items.filter { Self.isFavouritesFolder($0.folder) } }
    /// The folders shown as folders: all but Favourites, whose bookmarks are shown on their own.
    var otherFolders: [String] { folders.filter { !Self.isFavouritesFolder($0) } }

    var folders: [String] {
        var seen: Set<String> = [], list: [String] = []
        for f in items.compactMap(\.folder) + emptyFolders where seen.insert(f).inserted { list.append(f) }
        return list
    }

    /// Folders with nothing in them yet: the bookmarks file (Ufolio2's) only knows folders through
    /// the bookmarks in them, so these are kept beside it.
    private(set) var emptyFolders: [String] {
        get {
            // Read from settings once, then kept: the Favourites bar and every folder list read it on each redraw, and
            // each read copied the list out of settings again. Only this store writes its key.
            if let cached = memoryFolders { return cached }
            let read = emptyFoldersKey.map { UserDefaults.standard.stringArray(forKey: $0) ?? [] } ?? []
            memoryFolders = read
            return read
        }
        set {
            if let key = emptyFoldersKey { UserDefaults.standard.set(newValue, forKey: key) }
            memoryFolders = newValue
            objectWillChange.send()
        }
    }
    private var memoryFolders: [String]?
    /// Where the empty folders of the bookmarks in `file` are kept.
    static func emptyFoldersDefaultsKey(_ file: URL) -> String {
        let personal = AppPaths.support.appendingPathComponent("bookmarks.json")
        return file.standardizedFileURL == personal.standardizedFileURL ? "bookmarks.emptyFolders" : "bookmarks.emptyFolders." + file.standardizedFileURL.path
    }
    /// Each profile keeps its own: one key for every profile showed a folder made in one in all
    /// of them (and deleting it anywhere deleted it everywhere). Personal keeps the old key.
    /// Worked out once: the Favourites bar reads the folders on every frame.
    private let emptyFoldersKey: String?

    /// A name of only spaces made a folder with no name you could see.
    func addFolder(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !folders.contains(name) else { return }
        emptyFolders.append(name)
    }

    /// Renaming onto another folder's name merges the two (listed once).
    func renameFolder(_ old: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, old != new else { return }
        var list = items   // put back once (see update)
        for i in list.indices where list[i].folder == old { list[i].folder = new }
        items = list
        var seen = Set<String>()
        emptyFolders = emptyFolders.map { $0 == old ? new : $0 }.filter { seen.insert($0).inserted }
        save()
    }

    /// Removes the folder and the bookmarks in it.
    func deleteFolder(_ name: String) {
        for mark in items where mark.folder == name { keys[mark.id] = nil }   // not kept in the key cache for good
        items.removeAll { $0.folder == name }
        emptyFolders.removeAll { $0 == name }
        save()
    }

    // MARK: Undo, importing, tidying

    /// Everything as it is now, to put back with Undo.
    struct Snapshot {
        var items: [Bookmark]
        var emptyFolders: [String]
    }
    var snapshot: Snapshot { Snapshot(items: items, emptyFolders: emptyFolders) }

    func restore(_ snapshot: Snapshot) {
        items = snapshot.items
        emptyFolders = snapshot.emptyFolders
        save()
    }

    /// Adds the pages that aren't bookmarks yet, in their folders. How many were new.
    @discardableResult
    func importing(_ marks: [ImportedBookmark]) -> Int {
        var known = Set(items.map { Self.key($0.url) })
        let new = marks.filter { known.insert(Self.key($0.url)).inserted }
        items += new.map { Bookmark(title: HistoryStore.keptTitle($0.title), url: $0.url, folder: $0.folder) }
        // Folders with bookmarks in them now aren't empty: kept as empty, one emptied by Sync later stayed.
        let filled = Set(new.compactMap(\.folder))
        if emptyFolders.contains(where: filled.contains) { emptyFolders.removeAll(where: filled.contains) }
        if !new.isEmpty { save() }
        return new.count
    }

    /// Bookmarks of a page bookmarked already, higher up: the ones Tidy Up removes.
    var duplicateIDs: Set<UUID> { Self.duplicateIDs(in: items) }
    static func duplicateIDs(in items: [Bookmark]) -> Set<UUID> {
        var seen = Set<String>()
        return Set(items.filter { !seen.insert(key($0.url)).inserted }.map(\.id))
    }

    /// Ufolio Sync: puts the merged bookmarks in place.
    func replaceFromSync(_ new: [Bookmark]) {
        items = new
        // Bookmarks Sync removed left the key cache too (it only ever grew).
        let live = Set(new.map(\.id))
        if keys.keys.contains(where: { !live.contains($0) }) { keys = keys.filter { live.contains($0.key) } }
        // Folders Sync filled aren't empty now (as with importing): kept as empty, one emptied by Sync later stayed.
        let filled = Set(new.compactMap(\.folder))
        if emptyFolders.contains(where: filled.contains) { emptyFolders.removeAll(where: filled.contains) }
        save()
    }

    /// The same page, however it was written (Ufolio2's rule, so Sync matches across versions).
    static func key(_ u: URL) -> String {
        guard var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u.absoluteString }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased().strippingWWW
        var s = c.string ?? u.absoluteString
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private var saveWork: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "ufolio.bookmarks.save", qos: .utility)

    private func save() {
        startedDamaged = false   // a change made here (or by Sync): the list is real now
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes straight away (also as Ufolio quits, `waiting`).
    func saveNow(waiting: Bool = false) {
        saveWork?.cancel()
        saveWork = nil
        // Damaged, and nothing changed since: not written. Quitting before Sync had put the bookmarks back wrote the empty
        // list over the file, and the next launch took it as yours: Sync deleted every bookmark on your other Macs.
        guard let file, !keepFile, !startedDamaged else { return }
        let snapshot = items
        let write = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            if let data = try? encoder.encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }
        if waiting { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }
}
