import Foundation

/// Arc's sidebar, read from `~/Library/Application Support/Arc/StorableSidebar.json`: its Spaces
/// with their pinned tabs and folders, and the Favourites row. The file's shape is the one the
/// open-source arc-export reads; the keys for a Space's emoji and the Favourites row are read
/// only when present.
struct ArcSidebar: Equatable {
    struct Page: Equatable {
        var title: String
        var url: URL
    }
    struct Folder: Equatable {
        var name: String
        var pages: [Page]
    }
    struct Space: Equatable {
        var title: String
        var emoji: String?
        /// The top level of the Space's pinned section, in Arc's order.
        var pinned: [Page]
        /// Its folders, each with everything inside it (folders within folders included).
        var folders: [Folder]
    }
    var spaces: [Space]
    var favourites: [Page]

    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
    }

    /// nil when the file isn't Arc's sidebar.
    static func read(_ data: Data) -> ArcSidebar? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let containers = (json["sidebar"] as? [String: Any])?["containers"] as? [[String: Any]],
              let global = containers.firstIndex(where: { $0["global"] != nil }),
              containers.indices.contains(global + 1) else { return nil }
        let container = containers[global + 1]
        // Spaces and items are flat lists alternating an id with the thing itself.
        let spaces = ((container["spaces"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
        let itemList = ((container["items"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
        var items: [String: [String: Any]] = [:]
        var childrenOf: [String: [String]] = [:]
        for item in itemList {
            guard let id = item["id"] as? String else { continue }
            items[id] = item
            if let parent = item["parentID"] as? String { childrenOf[parent, default: []].append(id) }
        }
        /// A container's children in Arc's order (its own list when it has one).
        func children(_ id: String) -> [String] {
            let ordered = (items[id]?["childrenIds"] as? [String]) ?? []
            let known = childrenOf[id] ?? []
            // Sets: Array.contains on both made a big container's import slow (each item checked against every other).
            let knownSet = Set(known), orderedSet = Set(ordered)
            return ordered.filter { knownSet.contains($0) } + known.filter { !orderedSet.contains($0) }
        }
        func page(_ id: String) -> Page? {
            guard let tab = (items[id]?["data"] as? [String: Any])?["tab"] as? [String: Any],
                  let link = tab["savedURL"] as? String, let url = URL(string: link),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let title = (items[id]?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (tab["savedTitle"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url.host ?? link
            return Page(title: title, url: url)
        }
        /// A folder is Arc's "list". Anything else that isn't a tab (a split view, a note, an easel) used to become a
        /// folder too: a split view's tabs ended up in a folder named after it instead of among the pinned tabs.
        func isFolder(_ id: String) -> Bool { (items[id]?["data"] as? [String: Any])?["list"] != nil }
        /// Every page in a folder and the folders inside it. Each folder is visited once, so a
        /// damaged file with a folder inside itself (or two inside each other) can't loop forever.
        func everything(in id: String) -> [Page] {
            var seen = Set<String>()
            func walk(_ id: String) -> [Page] {
                guard seen.insert(id).inserted else { return [] }
                return children(id).flatMap { child -> [Page] in
                    if let page = page(child) { return [page] }
                    return walk(child)   // a folder, or a split view's tabs
                }
            }
            return walk(id)
        }

        var result: [Space] = []
        for space in spaces {
            let marks = (space["newContainerIDs"] as? [Any]) ?? (space["containerIDs"] as? [Any]) ?? []
            var pinnedContainer: String?
            for (i, mark) in marks.enumerated() where i + 1 < marks.count {
                let isPinned = (mark as? [String: Any])?["pinned"] != nil || (mark as? String) == "pinned"
                if isPinned, let id = marks[i + 1] as? String { pinnedContainer = id; break }
            }
            guard let pinnedContainer else { continue }
            let title = (space["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Space \(result.count + 1)"
            var pinned: [Page] = [], folders: [Folder] = []
            for id in children(pinnedContainer) {
                if isFolder(id) {
                    let name = (items[id]?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Folder"
                    folders.append(Folder(name: name, pages: everything(in: id)))
                } else if let page = page(id) {
                    pinned.append(page)
                } else {
                    pinned += everything(in: id)   // a split view: its tabs pinned; a note or easel: nothing
                }
            }
            result.append(Space(title: title, emoji: emoji(space), pinned: pinned, folders: folders))
        }
        // The Favourites row: its container follows a marker in topAppsContainerIDs.
        var favourites: [Page] = []
        let top = (container["topAppsContainerIDs"] as? [Any]) ?? []
        // Every one: each Arc profile has a row of its own, and only the first profile's was brought over.
        for id in top.compactMap({ $0 as? String }) { favourites += everything(in: id) }
        return ArcSidebar(spaces: result, favourites: favourites)
    }

    private static func emoji(_ space: [String: Any]) -> String? {
        let icon = (space["customInfo"] as? [String: Any])?["iconType"] as? [String: Any]
        let value = (icon?["emoji_v2"] as? String) ?? (icon?["emoji"] as? String)
        return value.flatMap { Orbit.isEmoji($0) ? $0 : nil }
    }
}

/// What an Arc import brought over, for the summary afterwards.
struct ArcImportSummary: Equatable {
    var orbits = 0
    var pinned = 0
    var folders = 0
    var favourites = 0
    /// Pinned tabs past an Orbit's 24, put in a bookmark folder named after the Space instead.
    var overflow = 0
    /// Some of those are there because Ufolio has all the Orbits it holds, so their Space couldn't become one.
    var noOrbit = false

    var isEmpty: Bool { orbits + pinned + folders + favourites + overflow == 0 }

    /// "Brought over 4 Orbits, 31 pinned tabs and 12 folders from Arc."
    var message: String {
        func count(_ n: Int, _ one: String, _ many: String) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
        let parts = [count(orbits, "Orbit", "Orbits"), count(pinned, "pinned tab", "pinned tabs"),
                     count(folders, "folder", "folders"), count(favourites, "Favourite", "Favourites")].compactMap { $0 }
        // Why they weren't pinned: with 12 Orbits already it isn't that one holds 24 tabs.
        let why = noOrbit ? "as Ufolio holds \(OrbitStore.limit) Orbits" : "as an Orbit holds 24"
        // Only tabs past an Orbit's 24 brought over: they're new bookmarks, but this said there was nothing new.
        guard !parts.isEmpty else {
            return overflow == 0 ? "You have everything from Arc already."
                : "\(overflow) pinned \(overflow == 1 ? "tab from Arc is" : "tabs from Arc are") in a bookmark folder, \(why)."
        }
        let list = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        let extra = overflow == 0 ? "" : " \(overflow) more pinned \(overflow == 1 ? "tab is" : "tabs are") in a bookmark folder, \(why)."
        return "Brought over \(list) from Arc.\(extra)"
    }
}

extension ArcSidebar {
    /// Each Space becomes an Orbit of the same name (or joins the one that has it), its pinned
    /// tabs that Orbit's pinned tabs, its folders that Orbit's folders, and Arc's Favourites Ufolio's Favourites.
    /// Anything already here is skipped. A folder there's no room for becomes a bookmark folder, "Space › Folder".
    func apply(to orbits: OrbitStore, bookmarks: BookmarkStore) -> ArcImportSummary {
        var summary = ArcImportSummary()
        // Arc's Favourites first: a page in a Space's folder too was kept there only (the first copy wins), and never
        // became a Favourite.
        var marks: [ImportedBookmark] = favourites.map { ImportedBookmark(title: $0.title, url: $0.url, folder: nil) }
        var folderNames = Set<String>()
        /// Which of `marks` are pinned tabs past an Orbit's 24.
        var overflowed = Set<Int>()
        /// Those of them whose Space there was no Orbit left for.
        var homeless = Set<Int>()
        for space in spaces {
            let before = orbits.orbits.count
            let name = OrbitStore.clean(space.title) ?? space.title   // as merge compares it
            let existing = orbits.orbits.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            let pinnedBefore = existing?.tiles.count ?? 0
            let result = orbits.merge(name: space.title, icon: space.emoji, colour: nil,
                                      pinned: space.pinned.map { PinnedPage(url: $0.url, title: $0.title) })
            if orbits.orbits.count > before { summary.orbits += 1 }
            if let id = result.orbit { summary.pinned += (orbits.orbit(id)?.tiles.count ?? 0) - pinnedBefore }
            for page in result.overflow {
                overflowed.insert(marks.count)
                if result.orbit == nil { homeless.insert(marks.count) }
                marks.append(ImportedBookmark(title: page.title, url: page.url, folder: space.title))
            }
            for folder in space.folders {
                let name = "\(space.title) › \(folder.name)"
                var left = folder.pages.map { PinnedPage(url: $0.url, title: $0.title) }
                if let id = result.orbit {
                    let merged = orbits.mergeFolder(name: folder.name, pages: left, into: id)
                    if merged.added > 0 { summary.folders += 1 }
                    left = merged.overflow
                }
                for page in left { marks.append(ImportedBookmark(title: page.title, url: page.url, folder: name)) }
            }
        }
        var seen = Set(bookmarks.items.map { BookmarkStore.key($0.url) })
        for (i, mark) in marks.enumerated() where seen.insert(BookmarkStore.key(mark.url)).inserted {
            // Counted only when they're new bookmarks: importing again found the same tabs past 24 (still not pinned),
            // and said they'd been put in a bookmark folder each time, where they already were.
            if overflowed.contains(i) { summary.overflow += 1; if homeless.contains(i) { summary.noOrbit = true }; continue }
            if let folder = mark.folder, folder.contains(" › ") { folderNames.insert(folder) }
            if mark.folder == nil { summary.favourites += 1 }
        }
        summary.folders += folderNames.count
        bookmarks.importing(marks)
        return summary
    }
}
